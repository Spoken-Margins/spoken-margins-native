import com.android.build.api.dsl.LibraryExtension

plugins { id("sm.feature") }

// The Terms and the voice licences are the iPhone app's own files, so the two can't say different things.
extensions.configure<LibraryExtension> {
    val iPhone = rootDir.parentFile.resolve("App/SpokenMarginsApp/Resources")
    sourceSets.getByName("main").assets.directories.add(iPhone.resolve("Legal").path)
    sourceSets.getByName("main").assets.directories.add(iPhone.resolve("Supertonic/licenses").path)
}
