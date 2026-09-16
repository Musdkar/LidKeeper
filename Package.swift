// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LidKeeper",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "LidKeeperCore", targets: ["LidKeeperCore"]),
        .executable(name: "LidKeeperApp", targets: ["LidKeeperApp"]),
        .executable(name: "LidKeeperWatchdog", targets: ["LidKeeperWatchdog"]),
        .executable(name: "LidKeeperCoreSelfTest", targets: ["LidKeeperCoreSelfTest"])
    ],
    targets: [
        .target(
            name: "LidKeeperCore",
            path: "Sources/LidKeeperCore",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "LidKeeperApp",
            dependencies: ["LidKeeperCore"],
            path: "Sources/LidKeeperApp",
            linkerSettings: [
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "LidKeeperWatchdog",
            dependencies: ["LidKeeperCore"],
            path: "Sources/LidKeeperWatchdog"
        ),
        .executableTarget(
            name: "LidKeeperCoreSelfTest",
            dependencies: ["LidKeeperCore"],
            path: "Sources/LidKeeperCoreSelfTest"
        )
    ]
)
