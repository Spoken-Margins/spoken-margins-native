plugins { id("sm.library") }

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.media3.exoplayer)
    implementation(libs.media3.session)
    implementation(libs.okhttp)
    implementation(libs.work)
}

tasks.withType<Test>().configureEach {
    // Robolectric tests have their own class loader, and the Swift library loads into only one per process.
    forkEvery = 1
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
}
