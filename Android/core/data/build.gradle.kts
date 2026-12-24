plugins { id("sm.library") }

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.okhttp)
    implementation(libs.jsoup)
    implementation(libs.datastore)
    implementation(libs.work)
    implementation(libs.pdfbox)
    implementation(libs.webkit)
}

// The page reader and the word list are the iPhone app's own files, packed as they are.
val importingAssets = tasks.register<Sync>("importingAssets") {
    val repository = rootDir.parentFile
    from(repository.resolve("App/SharedResources/browserTextCapture.js"))
    from(repository.resolve("App/SpokenMarginsApp/Resources/Kitten/lexicon.tsv"))
    into(layout.buildDirectory.dir("generated/importing-assets/importing"))
}
android.sourceSets.getByName("main").assets.directories.add(layout.buildDirectory.dir("generated/importing-assets").get().asFile.path)
tasks.named("preBuild") { dependsOn(importingAssets) }

tasks.withType<Test>().configureEach {
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
    systemProperty("repository.root", rootDir.parentFile.path)
}
