// swift-tools-version: 6.0
// The iPhone app's domain code (Packages/SessionKit) behind one C function, for the Android app and its JVM tests.
// Build it with Android/scripts/build-core.sh, which sets SM_ANDROID for phones and leaves it unset for the host.
import PackageDescription

let jdkInclude = Context.environment["JAVA_HOME"].map { ["-I", "\($0)/include", "-I", "\($0)/include/linux", "-I", "\($0)/include/darwin"] } ?? []
let isAndroid = Context.environment["SM_ANDROID"] == "1"
// The emulator journey's club server, on the computer running the emulator. build-core.sh allows it for x86_64 only.
let clubTestServer = isAndroid && Context.environment["SM_CLUB_TEST_SERVER"] == "1"

let package = Package(
    name: "AndroidCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "smcore", type: .dynamic, targets: ["AndroidCore"])],
    dependencies: [.package(path: "../../Packages/SessionKit")],
    targets: [
        // The JNI entry point. The Android NDK has jni.h; a host build takes it from the JDK.
        .target(name: "CJNIShim", cSettings: isAndroid ? [] : [.unsafeFlags(jdkInclude)]),
        .target(
            name: "AndroidCore",
            dependencies: [
                "CJNIShim",
                .product(name: "SessionKit", package: "SessionKit"),
                .product(name: "SessionKitAudio", package: "SessionKit"),
                .product(name: "SessionKitPersistence", package: "SessionKit"),
                .product(name: "SessionKitFeeds", package: "SessionKit"),
                .product(name: "SessionKitSharing", package: "SessionKit"),
                .product(name: "SessionKitEPUB", package: "SessionKit"),
                .product(name: "SessionKitSpeechFrontEnd", package: "SessionKit"),
            ],
            swiftSettings: clubTestServer ? [.define("SM_CLUB_TEST_SERVER")] : [],
            // Foundation's networking needs OpenSSL, which a static link leaves out without a word: the library then
            // builds and fails to load on the phone. `-z defs` makes a missing symbol fail here instead.
            linkerSettings: isAndroid
                ? [.linkedLibrary("ssl"), .linkedLibrary("crypto"), .unsafeFlags(["-Xlinker", "-z", "-Xlinker", "defs"])] : []
        ),
        .testTarget(name: "AndroidCoreTests", dependencies: ["AndroidCore"]),
    ]
)
