package com.spokenmargins.library

import androidx.compose.runtime.Composable
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services

/** The Library tab: the list, and the collection and Recently Deleted pages that open over it. */
@Composable
fun LibraryScreen(services: Services, navigator: Navigator) = LibraryHome(services, navigator)

/** One item's page. */
@Composable
fun ItemScreen(services: Services, navigator: Navigator, itemId: String) = ItemPage(services, navigator, itemId)
