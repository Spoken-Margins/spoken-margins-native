import com.android.build.api.dsl.ApplicationExtension

plugins { id("sm.app") }

/** The processors `scripts/build-core.sh` has built the Swift core for. An app without it can't open a Library. */
val builtCores = listOf("arm64-v8a", "x86_64").filter {
    rootDir.resolve("core/bridge/src/main/jniLibs/$it/libsmcore.so").exists()
}

extensions.configure<ApplicationExtension> {
    namespace = "com.spokenmargins.app"
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    defaultConfig {
        // The web app's wrapper is com.spokenmargins.android, so both can be installed.
        applicationId = "com.spokenmargins.listener"
        minSdk = 28
        targetSdk = 37
        versionCode = 1
        versionName = "0.1"
        // The other libraries come for every processor. Packing them where the core is missing makes an app that
        // installs there and then stops, and Google Play would offer it to those devices.
        ndk { abiFilters += builtCores.ifEmpty { listOf("arm64-v8a", "x86_64") } }
    }
    buildFeatures.compose = true
    buildFeatures.buildConfig = true
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_21
        targetCompatibility = JavaVersion.VERSION_21
    }
    testOptions.unitTests.isIncludeAndroidResources = true
    // Each of the text reader's jars carries the same GraalVM notes, which a phone never reads.
    packaging.resources.excludes += "META-INF/native-image/**"
    // Nor its C headers, build files or command-line program.
    packaging.resources.excludes += listOf("lib/*/include/**", "lib/*/lib/**", "lib/*/tesseract*")
    packaging.jniLibs.excludes += "lib/*/lib/**"
}

dependencies {
    for (name in listOf("bridge", "data", "design", "player", "voices", "recording")) implementation(project(":core:$name"))
    for (name in listOf("library", "importing", "following", "nowplaying", "margins", "sharing", "settings", "notes", "friends", "firstrun", "widgets", "clubs"))
        implementation(project(":feature:$name"))
    implementation(libs.navigation.compose)
    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testRuntimeOnly(files(rootDir.resolve("gradle/robolectric")))
    testImplementation(platform(libs.compose.bom))
    testImplementation(libs.compose.test.junit4)
    debugImplementation(libs.compose.test.manifest)
}

tasks.withType<Test>().configureEach {
    systemProperty("robolectric.dependency.repo.url", "https://maven-central.storage-download.googleapis.com/maven2")
}

// TEST ONLY, never merged: the emulator workflow installs app-debug.apk, so put the release bundle's own app there.
extensions.configure<ApplicationExtension> { buildTypes.getByName("release").signingConfig = signingConfigs.getByName("debug") }
val built = layout.buildDirectory.dir("outputs").get().asFile
tasks.matching { it.name == "assembleDebug" }.configureEach {
    dependsOn("packageReleaseUniversalApk")
    val from = built; doLast {
        val release = from.resolve("apk_from_bundle").walk().single { it.extension == "apk" }
        release.copyTo(from.resolve("apk/debug/app-debug.apk"), overwrite = true)
        println("Release app from the bundle: ${release.name}, ${release.length()} bytes")
    }
}
