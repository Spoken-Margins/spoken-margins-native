plugins { id("sm.library") }

tasks.withType<Test>().configureEach {
    // `scripts/build-core.sh host` builds this. Tests that need it skip themselves when it is absent.
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
    inputs.files(rootDir.resolve("bridge/.build/debug/libsmcore.so")) // a new core means a new run
    systemProperty("repository.root", rootDir.parentFile.path)
}
