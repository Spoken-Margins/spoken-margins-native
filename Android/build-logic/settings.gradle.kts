pluginManagement {
    repositories { maven("https://maven-central.storage-download.googleapis.com/maven2"); google(); mavenCentral(); gradlePluginPortal() }
}
dependencyResolutionManagement {
    repositories { maven("https://maven-central.storage-download.googleapis.com/maven2"); google(); mavenCentral(); gradlePluginPortal() }
    versionCatalogs { create("libs") { from(files("../gradle/libs.versions.toml")) } }
}
rootProject.name = "build-logic"
