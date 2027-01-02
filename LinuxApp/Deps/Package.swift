// swift-tools-version: 6.0
// The third-party modules the app's code needs on Linux. Only LinuxApp/build.py builds this; the app never does.
import PackageDescription

let package = Package(
    name: "LinuxAppDeps",
    products: [.library(name: "LinuxAppDeps", type: .static, targets: ["Deps"])],
    dependencies: [
        .package(url: "https://github.com/OpenCombine/OpenCombine.git", exact: "0.14.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1")
    ],
    targets: [
        .target(name: "Deps", dependencies: [
            .product(name: "OpenCombine", package: "OpenCombine"),
            .product(name: "OpenCombineFoundation", package: "OpenCombine"),
            .product(name: "OpenCombineDispatch", package: "OpenCombine"),
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "Crypto", package: "swift-crypto")
        ])
    ]
)
