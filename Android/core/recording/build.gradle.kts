plugins { id("sm.library") }

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.androidx.annotation)
}

tasks.withType<Test>().configureEach {
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
    inputs.files(rootDir.resolve("bridge/.build/debug/libsmcore.so")) // a new core means a new run
}
