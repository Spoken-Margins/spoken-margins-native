package com.spokenmargins.following

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services

@Composable
fun FollowingScreen(services: Services, navigator: Navigator) {
    Text("FollowingScreen")
}

@Composable
fun SourceScreen(services: Services, navigator: Navigator, sourceId: String) {
    Text("SourceScreen")
}
