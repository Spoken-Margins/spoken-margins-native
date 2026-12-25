plugins { id("sm.library") }

// The bundled Kitten voice and the voice catalog are the iPhone app's own files, packed as they are.
val appResources = rootDir.resolve("../App/SpokenMarginsApp/Resources")

android {
    sourceSets.getByName("main").assets.directories.apply {
        add(appResources.resolve("Kitten").path)
        add(appResources.resolve("VoiceCatalog").path)
    }
}

// A checkout without Git LFS has a 133-byte pointer where the model should be, which would ship a voice that can't read.
val checkKitten = tasks.register("checkKittenModel") {
    val model = appResources.resolve("Kitten/kitten_tts_nano_v0_8.onnx")
    doLast { check(model.length() > 1_000_000) { "$model is a Git LFS pointer. Run: git lfs pull" } }
}
tasks.named("preBuild") { dependsOn(checkKitten) }

// Tests run on this computer, so they take ONNX Runtime's desktop build in place of the Android one.
configurations.matching { it.name.endsWith("UnitTestRuntimeClasspath") }.configureEach {
    exclude(group = "com.microsoft.onnxruntime", module = "onnxruntime-android")
}

// The very file the app ships, for OnnxPrivacyTest to look inside.
val onnxAndroid = libs.onnxruntime.asProvider()
val shippedOnnx: Configuration = configurations.detachedConfiguration(onnxAndroid.get()).also { it.isTransitive = false }

tasks.withType<Test>().configureEach {
    systemProperty("sm.onnxAar", shippedOnnx.singleFile.path)
    systemProperty("smcore.path", rootDir.resolve("bridge/.build/debug/libsmcore.so").path)
    inputs.files(rootDir.resolve("bridge/.build/debug/libsmcore.so")) // a new core means a new run
    systemProperty("sm.resources", appResources.path)
    // The downloaded voices' models, when they have been fetched (see DownloadedVoiceModelsTest).
    systemProperty("sm.voiceModels", providers.environmentVariable("SM_VOICE_MODELS").getOrElse(""))
    maxHeapSize = "2g"
}

dependencies {
    implementation(project(":core:bridge"))
    implementation(libs.onnxruntime)
    implementation(libs.okhttp)
    implementation(libs.work)
    testImplementation(libs.onnxruntime.jvm)
    testImplementation(libs.work.testing)
}
