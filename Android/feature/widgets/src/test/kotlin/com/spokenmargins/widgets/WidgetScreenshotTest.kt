package com.spokenmargins.widgets

import android.app.Activity
import android.app.Application
import android.os.Looper
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import android.view.View
import android.view.View.MeasureSpec
import android.widget.FrameLayout
import androidx.test.core.app.ApplicationProvider
import com.github.takahirom.roborazzi.captureRoboImage
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp-xxhdpi")
class WidgetScreenshotTest {
    private val context = ApplicationProvider.getApplicationContext<Application>()
    private val playing = Snapshot("The long history of salt and the roads it built", "Margins of History", playing = true)

    private fun shot(name: String, snapshot: Snapshot, widthDp: Int) {
        val density = context.resources.displayMetrics.density
        val controller = Robolectric.buildActivity(Activity::class.java)
        controller.get().setTheme(android.R.style.Theme_DeviceDefault_NoActionBar)
        val activity = controller.setup().get()
        val parent = FrameLayout(activity)
        val view = ListeningWidget.build(context, snapshot, wide = widthDp >= 250).apply(context, parent)
        view.measure(
            MeasureSpec.makeMeasureSpec((widthDp * density).toInt(), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec((72 * density).toInt(), MeasureSpec.EXACTLY))
        parent.addView(view, view.measuredWidth, view.measuredHeight)
        activity.setContentView(parent)
        shadowOf(Looper.getMainLooper()).idle()
        view.captureRoboImage("build/outputs/roborazzi/$name.png")
    }

    private fun set(theme: String) {
        shot("playing-$theme", playing, 360)
        shot("paused-$theme", playing.copy(playing = false), 360)
        shot("narrow-$theme", playing, 200)
        shot("empty-$theme", Snapshot(), 360)
    }

    @Test fun light() = set("light")

    @Test @Config(qualifiers = "+night") fun dark() = set("dark")

    @Test @Config(fontScale = 2f) fun largeFont() = set("large-font")
}
