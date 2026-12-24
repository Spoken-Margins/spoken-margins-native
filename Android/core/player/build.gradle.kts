plugins { id("sm.library") }

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.media3.exoplayer)
    implementation(libs.media3.session)
    implementation(libs.okhttp)
    implementation(libs.work)
}

tasks.withType<Test>().configureEach {
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
}
