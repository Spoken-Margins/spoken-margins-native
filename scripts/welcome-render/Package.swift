// swift-tools-version:6.0
// Renders the bundled welcome piece (#4712) with Phonon on the Mac. Kept out of SessionKit and SessionKitTools so
// their CI builds never fetch Phonon's compiled core; run it through scripts/render-welcome-piece.sh.
import PackageDescription

let package = Package(
    name: "welcome-render",
    platforms: [.macOS(.v15)],
    dependencies: [
        // The same Phonon runtime the app links (project.yml, #2704).
        .package(url: "https://github.com/gradium-ai/xn-ptts", exact: "0.4.2"),
    ],
    targets: [
        .executableTarget(
            name: "welcome-render",
            dependencies: [.product(name: "ptts", package: "xn-ptts")],
            path: "Sources"
        ),
    ]
)
