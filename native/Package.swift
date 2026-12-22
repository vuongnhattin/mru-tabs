// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MRUTabs",
    platforms: [
        .macOS("15.0")
    ],
    products: [
        .executable(name: "MRUTabs", targets: ["MRUTabsApp"]),
        .executable(name: "mrutabs-relay", targets: ["MRUTabsRelay"]),
        .library(name: "MRUTabsShared", targets: ["MRUTabsShared"]),
        .library(name: "MRUTabsCore", targets: ["MRUTabsCore"])
    ],
    targets: [
        .target(
            name: "MRUTabsShared",
            dependencies: []
        ),
        .target(
            name: "MRUTabsCore",
            dependencies: ["MRUTabsShared"]
        ),
        .executableTarget(
            name: "MRUTabsApp",
            dependencies: ["MRUTabsShared", "MRUTabsCore"]
        ),
        .executableTarget(
            name: "MRUTabsRelay",
            dependencies: ["MRUTabsShared"]
        ),
        .testTarget(
            name: "MRUTabsSharedTests",
            dependencies: ["MRUTabsShared"]
        ),
        .testTarget(
            name: "MRUTabsCoreTests",
            dependencies: ["MRUTabsCore"]
        )
    ]
)
