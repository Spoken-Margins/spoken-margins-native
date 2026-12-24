plugins { id("sm.feature") }

// The starter catalog the iPhone app ships, read by `following.catalog`.
android.sourceSets.getByName("main").assets.directories.add(rootDir.parentFile.resolve("Site/onboarding/catalog/v1").path)

dependencies {
    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)
}
