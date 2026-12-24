// An Android library with no screens. Its namespace follows its path: :core:player is com.spokenmargins.core.player.
import com.android.build.api.dsl.LibraryExtension

plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.plugin.serialization")
}

val catalog = extensions.getByType<VersionCatalogsExtension>().named("libs")

extensions.configure<LibraryExtension> {
    namespace = "com.spokenmargins" + path.replace(':', '.')
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    defaultConfig { minSdk = 28 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_21
        targetCompatibility = JavaVersion.VERSION_21
    }
    testOptions.unitTests.isIncludeAndroidResources = true
}

tasks.withType<Test>().configureEach {
    // Robolectric runs the newest Android it has a build for, which trails compileSdk.
    systemProperty("robolectric.enabledSdks", "36")
    systemProperty("robolectric.dependency.repo.url", "https://maven-central.storage-download.googleapis.com/maven2")
    systemProperty("robolectric.graphicsMode", "NATIVE")
}

dependencies {
    if (path != ":core:contracts") add("api", project(":core:contracts"))
    add("api", catalog.findLibrary("coroutines-android").get())
    add("api", catalog.findLibrary("serialization-json").get())
    add("testImplementation", catalog.findLibrary("junit").get())
    add("testImplementation", catalog.findLibrary("coroutines-test").get())
    add("testImplementation", catalog.findLibrary("robolectric").get())
}
