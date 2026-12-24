package com.spokenmargins.settings

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services

@Composable
fun SettingsScreen(services: Services, navigator: Navigator) {
    Text("SettingsScreen")
}

@Composable
fun VoicesScreen(services: Services, navigator: Navigator) {
    Text("VoicesScreen")
}
