import java.net.URI
import java.security.MessageDigest

plugins { id("sm.library") }

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.okhttp)
    implementation(libs.play.integrity)
    implementation(libs.jsoup)
    implementation(libs.datastore)
    implementation(libs.work)
    testImplementation(libs.mockwebserver)
    implementation(libs.pdfbox)
    implementation(libs.webkit)
    // Reading scanned pages (Tesseract, Apache 2.0). The phone gets the Android libraries; tests run this computer's.
    val host = if (System.getProperty("os.name").startsWith("Mac")) "macosx-arm64" else "linux-x86_64"
    for (library in listOf(libs.tesseract, libs.leptonica, libs.javacpp)) {
        implementation(library)
        for (abi in listOf("android-arm64", "android-x86_64")) implementation(variantOf(library) { classifier(abi) })
        testRuntimeOnly(variantOf(library) { classifier(host) })
    }
    implementation(libs.media3.transformer)
}

// The English model, fetched when the app is built and checked against its published bytes.
val textModel = tasks.register("textModel") {
    val target = layout.buildDirectory.file("generated/text-model/importing/eng.traineddata")
    val address = "https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/87416418657359cb625c412a48b6e1d6d41c29bd/eng.traineddata"
    val expected = "7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2"
    outputs.file(target)
    inputs.property("sha256", expected)
    doLast {
        val bytes = URI(address).toURL().openStream().use { it.readBytes() }
        val actual = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        check(actual == expected) { "eng.traineddata is not the file expected: $actual" }
        target.get().asFile.apply { parentFile.mkdirs() }.writeBytes(bytes)
    }
}

// The page reader and the word list are the iPhone app's own files, packed as they are.
val importingAssets = tasks.register<Sync>("importingAssets") {
    val repository = rootDir.parentFile
    from(repository.resolve("App/SharedResources/browserTextCapture.js"))
    from(repository.resolve("App/SpokenMarginsApp/Resources/Kitten/lexicon.tsv"))
    into(layout.buildDirectory.dir("generated/importing-assets/importing"))
}
android.sourceSets.getByName("main").assets.directories.add(layout.buildDirectory.dir("generated/importing-assets").get().asFile.path)
android.sourceSets.getByName("main").assets.directories.add(layout.buildDirectory.dir("generated/text-model").get().asFile.path)
tasks.named("preBuild") { dependsOn(importingAssets, textModel) }

tasks.withType<Test>().configureEach {
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
    inputs.files(rootDir.resolve("bridge/.build/debug/libsmcore.so")) // a new core means a new run
    systemProperty("repository.root", rootDir.parentFile.path)
}
