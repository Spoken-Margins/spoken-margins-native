package com.spokenmargins.app

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Every tab name stays whole on one line at the largest text size (#7188). */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE) // Real glyph widths.
class TabBarTest {
    @get:Rule val compose = createComposeRule()

    @Test @Config(qualifiers = "w411dp-h891dp-xxhdpi") fun aPixelAtTheLargestText() = everyNameIsWhole()

    @Test @Config(qualifiers = "w320dp-h640dp-xhdpi") fun aNarrowPhoneAtTheLargestText() = everyNameIsWhole()

    private fun everyNameIsWhole() {
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, 2f)) {
                SpokenMarginsTheme { AppRoot(FakeServices()) }
            }
        }
        for (name in listOf("Library", "Following", "Margins", "Settings")) {
            val layouts = mutableListOf<TextLayoutResult>()
            // The Library screen's own title says "Library" too, so ask for the one inside a tab.
            compose.onNode(hasText(name) and hasAnyAncestor(isSelectable()), useUnmergedTree = true)
                .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
            val layout = layouts.single()
            assertEquals("$name breaks", 1, layout.lineCount)
            // Not hasVisualOverflow: a one-line label narrower than its tab reports that too.
            assertFalse("$name is cut", layout.isLineEllipsized(0) || layout.getLineRight(0) - layout.getLineLeft(0) > layout.size.width)
        }
    }
}
