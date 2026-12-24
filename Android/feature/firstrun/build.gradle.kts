import com.android.build.api.dsl.LibraryExtension

plugins { id("sm.feature") }

// The sample paper and the welcome recording are the iPhone app's own files.
extensions.configure<LibraryExtension> {
    val iPhone = rootDir.parentFile.resolve("App/SpokenMarginsApp/Resources")
    sourceSets.getByName("main").assets.directories.add(iPhone.resolve("SamplePaper").path)
    sourceSets.getByName("main").assets.directories.add(iPhone.resolve("Welcome").path)
}
