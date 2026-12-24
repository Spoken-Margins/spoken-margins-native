plugins { id("sm.library") }

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.okhttp)
    implementation(libs.jsoup)
    implementation(libs.datastore)
    implementation(libs.work)
    implementation(libs.media3.transformer)
}

tasks.withType<Test>().configureEach {
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
    systemProperty("repository.root", rootDir.parentFile.path)
}
