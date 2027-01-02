// swift-tools-version: 6.0
import PackageDescription

// The app's own SessionKit, run on a host: the prompt it gives a listener's AI, its article import, its link list
// reader and its stop placing. Not part of the app or of any build.
let package = Package(
    name: "appcheck",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../../../Packages/SessionKit")],
    targets: [
        .executableTarget(name: "appcheck", dependencies: [
            .product(name: "SessionKit", package: "SessionKit"),
            .product(name: "SessionKitSharing", package: "SessionKit"),
            .product(name: "SessionKitPersistence", package: "SessionKit"),
        ]),
    ]
)
