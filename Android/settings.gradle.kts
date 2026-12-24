// Google mirrors Maven Central, which rate-limits cloud machines that share an address (HTTP 429).
pluginManagement {
    includeBuild("build-logic")
    repositories { maven("https://maven-central.storage-download.googleapis.com/maven2"); google(); mavenCentral(); gradlePluginPortal() }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories { maven("https://maven-central.storage-download.googleapis.com/maven2"); google(); mavenCentral() }
}
rootProject.name = "SpokenMargins"
include(":app")
include(":core:contracts", ":core:bridge", ":core:data", ":core:design", ":core:player", ":core:voices", ":core:recording")
include(
    ":feature:library", ":feature:importing", ":feature:following", ":feature:nowplaying", ":feature:margins",
    ":feature:widgets",
    ":feature:sharing", ":feature:settings", ":feature:notes", ":feature:friends", ":feature:firstrun", ":feature:clubs",
)
