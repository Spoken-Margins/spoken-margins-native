package com.spokenmargins.importing

import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import com.spokenmargins.contracts.ImportHost
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

class HostApplication : Application(), ImportHost {
    override val importer = ScriptedImporter { ImportResult.Added("item", title = "Shared") }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], application = HostApplication::class)
class ShareActivityTest {
    private val application = RuntimeEnvironment.getApplication() as HostApplication

    private fun share(intent: Intent): List<ImportRequest> {
        Robolectric.buildActivity(ShareActivity::class.java, intent).setup()
        shadowOf(android.os.Looper.getMainLooper()).idle()
        return application.importer.asked
    }

    private fun send(type: String) = Intent(Intent.ACTION_SEND).setType(type)

    @Test fun aSharedLinkIsImportedAsALink() {
        val asked = share(send("text/plain").putExtra(Intent.EXTRA_TEXT, "https://example.com/essay"))
        assertEquals(listOf(ImportRequest.Link("https://example.com/essay")), asked)
    }

    @Test fun sharedWordsKeepTheTitleTheyCameWith() {
        val asked = share(send("text/plain").putExtra(Intent.EXTRA_SUBJECT, "Tides").putExtra(Intent.EXTRA_TEXT, "The sea rises.\nTwice."))
        assertEquals(listOf(ImportRequest.PlainText("Tides", "The sea rises.\nTwice.")), asked)
    }

    /** A `file:` address could name the app's own database. */
    @Test fun aFileAddressFromAnotherAppIsNotRead() {
        val asked = share(send("text/plain").putExtra(Intent.EXTRA_STREAM, Uri.parse("file:///data/data/x/databases/library")))
        assertEquals(emptyList<ImportRequest>(), asked)
    }

    @Test fun theShareSheetAndOpenWithOfferTheApp() {
        val expected = ComponentName(application, ShareActivity::class.java)
        fun handlers(intent: Intent) = application.packageManager.queryIntentActivities(intent, 0)
            .map { ComponentName(it.activityInfo.packageName, it.activityInfo.name) }
        for (type in listOf("text/plain", "application/pdf", "application/epub+zip", "audio/mpeg")) {
            assertEquals("send $type", listOf(expected), handlers(send(type).addCategory(Intent.CATEGORY_DEFAULT)))
        }
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse("content://files/1"), "application/pdf")
        assertEquals(listOf(expected), handlers(view.addCategory(Intent.CATEGORY_DEFAULT)))
    }
}
