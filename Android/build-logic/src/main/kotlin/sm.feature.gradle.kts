// A library with Compose screens and screenshot tests (`recordRoborazziDebug` writes them to build/outputs/roborazzi).
import com.android.build.api.dsl.LibraryExtension

plugins {
    id("sm.library")
    id("org.jetbrains.kotlin.plugin.compose")
    id("io.github.takahirom.roborazzi")
}

val catalog = extensions.getByType<VersionCatalogsExtension>().named("libs")

extensions.configure<LibraryExtension> { buildFeatures.compose = true }

dependencies {
    if (path != ":core:design") add("api", project(":core:design"))
    add("api", platform(catalog.findLibrary("compose-bom").get()))
    for (name in listOf("compose-ui", "compose-material3", "compose-icons", "compose-tooling-preview", "lifecycle-compose",
        "lifecycle-viewmodel", "activity-compose")) add("api", catalog.findLibrary(name).get())
    add("debugImplementation", catalog.findLibrary("compose-tooling").get())
    add("debugImplementation", catalog.findLibrary("compose-test-manifest").get())
    for (name in listOf("compose-test-junit4", "roborazzi", "roborazzi-compose"))
        add("testImplementation", catalog.findLibrary(name).get())
}
