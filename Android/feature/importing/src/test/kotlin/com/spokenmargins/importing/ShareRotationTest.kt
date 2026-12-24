package com.spokenmargins.importing

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Looper
import com.spokenmargins.contracts.ImportRequest
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.io.InputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(application = HostApplication::class)
class ShareRotationTest {
    private val application = RuntimeEnvironment.getApplication() as HostApplication

    @Test fun turningThePhoneDuringACopyStillAddsTheFile() {
        val uri = Uri.parse("content://files/report.txt")
        val reading = CountDownLatch(1)
        val release = CountDownLatch(1)
        shadowOf(application.contentResolver).registerInputStream(uri, object : InputStream() {
            private var sent = false
            override fun read(): Int {
                reading.countDown()
                release.await(10, TimeUnit.SECONDS)
                return if (sent) -1 else 'a'.code.also { sent = true }
            }
        })
        val intent = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, uri)
        val controller = Robolectric.buildActivity(ShareActivity::class.java, intent).setup()
        check(reading.await(10, TimeUnit.SECONDS)) { "the copy never started" }
        controller.recreate()
        release.countDown()
        val deadline = System.currentTimeMillis() + 5_000
        while (application.importer.asked.isEmpty() && System.currentTimeMillis() < deadline) {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        assertEquals(1, application.importer.asked.filterIsInstance<ImportRequest.File>().size)
    }

    @Test fun webViewUsageStatisticsAreOptedOut() {
        val info = application.packageManager.getApplicationInfo(application.packageName, PackageManager.GET_META_DATA)
        assertEquals(true, info.metaData?.getBoolean("android.webkit.WebView.MetricsOptOut"))
    }
}
