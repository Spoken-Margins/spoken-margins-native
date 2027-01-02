// swift-tools-version: 6.0
import PackageDescription

// The app's own matching code, symlinked from SessionKit, behind a small JSON-lines tool. Measures what ships.
let package = Package(name: "anchortool", targets: [
    .executableTarget(name: "anchortool", swiftSettings: [.swiftLanguageMode(.v5)])
])
