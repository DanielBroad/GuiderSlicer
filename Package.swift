// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "GuiderSlicer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GuiderSlicer", targets: ["GuiderSlicer"]),
        .library(name: "GuiderCore", targets: ["GuiderCore"]),
    ],
    targets: [
        .target(name: "GuiderCore"),
        .executableTarget(
            name: "GuiderSlicer",
            dependencies: ["GuiderCore"]
        ),
        .testTarget(
            name: "GuiderCoreTests",
            dependencies: ["GuiderCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
