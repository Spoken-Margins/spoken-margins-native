plugins { id("sm.feature") }

dependencies {
    // Pictures of items from feeds, as the iPhone's Library shows them.
    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)
}
