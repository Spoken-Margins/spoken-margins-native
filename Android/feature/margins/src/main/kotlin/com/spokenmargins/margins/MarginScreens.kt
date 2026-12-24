package com.spokenmargins.margins

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services

@Composable
fun MarginsScreen(services: Services, navigator: Navigator) {
    Text("MarginsScreen")
}

@Composable
fun MarginScreen(services: Services, navigator: Navigator, marginId: String) {
    Text("MarginScreen")
}

@Composable
fun CaptureScreen(services: Services, navigator: Navigator, written: Boolean, replyToId: String?) {
    Text("CaptureScreen")
}
