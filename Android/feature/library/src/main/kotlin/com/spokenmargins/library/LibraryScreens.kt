package com.spokenmargins.library

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services

@Composable
fun LibraryScreen(services: Services, navigator: Navigator) {
    Text("LibraryScreen")
}

@Composable
fun ItemScreen(services: Services, navigator: Navigator, itemId: String) {
    Text("ItemScreen")
}
