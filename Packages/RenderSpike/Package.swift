// swift-tools-version: 6.0

import PackageDescription

// Render spike (12-18): compiles real app view files for macOS and writes PNGs with ImageRenderer, so a
// session with no simulator can look at a screen. `Sources/RenderSpike/AppViews/` holds symlinks to the
// app's own files, not copies. The app never links this package.
let package = Package(
    name: "RenderSpike",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../SessionKit")],
    targets: [
        .executableTarget(
            name: "RenderSpike",
            dependencies: [
                .product(name: "SessionKit", package: "SessionKit"),
                .product(name: "SessionKitPersistence", package: "SessionKit"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
