# Spoken Margins for Android

A native Android app (Kotlin, Compose, Media3) on the iPhone app's own domain code. `Packages/SessionKit` is compiled for Android with the [Swift SDK for Android](https://swift.org/documentation/articles/swift-sdk-for-android-getting-started.html), so the Library database, feeds, packets and text handling behave the same on both. `Web/android/` is a different, older thing: a WebView around the web app.

## Build and test

On Linux (a cloud session, or a computer with JDK 21):

```sh
Android/scripts/setup.sh                    # once: Android SDK, Swift, SQLite's source. A few minutes.
source Android/scripts/env.sh               # in each shell
Android/scripts/build-core.sh host          # the Swift core for this computer, about 2 minutes; JVM tests load it
cd Android
./gradlew :feature:library:testDebugUnitTest          # one module's tests
./gradlew :feature:library:recordRoborazziDebug       # its screenshots, into build/outputs/roborazzi/
swift test --package-path bridge                      # the Swift side of the bridge
scripts/build-core.sh arm64-v8a && ./gradlew :app:assembleDebug   # an APK a phone can run
```

Book clubs have their own server. To test them for real, run `research/B4/server` locally with `clubs on` and set
`SM_CLUB_SERVER=http://127.0.0.1:8795` for `swift test --package-path bridge --filter ClubTests`. The emulator journey
does the same with two listeners in the app itself.

Run one of these at a time on a small machine: the release Swift build and Gradle each use about 4 GB. Run only your module's tasks while you work. Before you push a change under `Android/`, run `./gradlew testDebugUnitTest`, which is every module (`:app:testDebugUnitTest` alone is 4 tests). It takes about 20 minutes.

Each pull request that changes the app runs all of them (`Android/scripts/compile-check.sh kotlin`) and fails on a failed test, on a skip that `Android/scripts/allowed-skips.txt` does not list, and on a test that never ran. Without the host core from `build-core.sh host`, many tests skip and Gradle still says it passed.

## A release build

Making the signing key, signing and uploading are the owner's. This part needs no key:

```
Android/scripts/build-core.sh arm64-v8a
cd Android && ./gradlew :app:bundleRelease :app:assembleRelease -PsmPlayCloudProject=104688922344   # makes share links
```

The bundle for Google Play is `app/build/outputs/bundle/release/app-release.aab`; the app file is
`app/build/outputs/apk/release/app-release-unsigned.apk`. Both hold only the processors whose Swift core is built.
No code is stripped or renamed, so a release differs from a debug build in two ways: it can't be debugged, and book
clubs are off. Every upload needs a higher `versionCode` in `app/build.gradle.kts`. The application id
`com.spokenmargins.listener` can never change after the first upload.

Making share links is off in a build unless it is given the Google Cloud project that checks installs:
`-PsmPlayCloudProject=<project number>`. The server must be set up for it too (`research/B4/README.md`, "Android
installs"), and only a copy installed from Google Play passes the check.

## How it fits together

- `bridge/`: a Swift package with one entry point, `sm_core_call(method, json) -> json`. Each area has one file in `Sources/AndroidCore/Handlers/` and names its methods `area.verb`.
- `core/bridge`: `SwiftCore.call("library.list")` from Kotlin. A Swift error arrives as `SwiftCoreException(code, message)`. JVM tests run the real Swift code, so don't fake it.
- `core/contracts`: the interfaces and data classes every module shares (`Services`, `Navigator`), and `FakeServices` with sample content.
- `core/data`, `core/player`, `core/voices`, `core/recording`: the real services.
- `feature/*`: screens. Each takes `(services, navigator)` and depends only on `core:contracts` and `core:design`.
- `app`: navigation (`AppRoot`) and the list of real services (`AppServices`).

## Rules

1. **Swift decides, Kotlin draws.** If SessionKit already has the rule, the parser or the wording, add a handler and call it. Write domain logic in Kotlin only for what the iPhone app does with Apple frameworks (audio, PDF pages, speech, storage locations).
2. **Never send a whole stored record back.** Swift's `Item`, `Interjection` and `Session` have fields Kotlin doesn't know. A handler that changes one loads it, changes the fields it was given and saves it.
3. **Text offsets are UTF-16** on both sides of the bridge. Convert Swift character offsets in the handler.
4. **Packets stay importable by every shipped iPhone build.** Use `SessionKitSharing`; never write a packet in Kotlin.
5. **Look at what you build.** Every screen has a Roborazzi screenshot test in light, dark, and at 200% font size. Open the pictures. `Design/visual-language.md` has the look, and `core/design` has its colours and type. The app should feel at home on Android: back gestures, Material sheets and menus, TalkBack labels, 48 dp targets.
6. **Colour never carries meaning alone.**
7. **A module declares its own manifest entries** (services, permissions, intent filters) in its own `src/main/AndroidManifest.xml`. Gradle merges them.
8. **No tracking, and nothing leaves the phone** beyond what the iPhone app sends.

9. **After a write to the Library database, call `StoreChanges.changed()`**, and re-read when its `version` moves. Other areas add items and Margins too.
10. **Check a new test really ran.** Look for its method name in `build/test-results`; a green build alone once hid tests that never started.

## Who changes what

Each piece of work owns its folders. To change a file you don't own, ask its owner, except for two shared files: in `AppServices.kt` replace your own service's line, and in `libs.versions.toml` add your own library. An interface in `core/contracts` belongs to whoever builds the real service. Adding a field with a default or a new method is fine (update the fake in the same commit). Renaming or removing one is not.
