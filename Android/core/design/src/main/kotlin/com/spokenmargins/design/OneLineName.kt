package com.spokenmargins.design

import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.sp

/**
 * The name on a tab or on one segment of a button, which gets an equal share of the width. At the largest text sizes
 * that share is narrower than a word like "Following", which then broke inside the word (#7188). A name that doesn't
 * fit gets smaller instead, down to a size that still fits four tabs across a 320 dp phone at 200% text.
 */
@Composable
fun OneLineName(name: String) =
    Text(name, maxLines = 1, autoSize = TextAutoSize.StepBased(6.sp, LocalTextStyle.current.fontSize, 0.25.sp))
