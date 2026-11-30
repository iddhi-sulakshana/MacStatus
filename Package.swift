// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacStatus",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MacStatus",
            dependencies: ["ChargeLimitKit"],
            path: "Sources/MacStatus"
        ),
        // Root LaunchDaemon that pauses charging at the user's limit (the app can't write the SMC itself).
        .executableTarget(
            name: "MacStatusChargeHelper",
            dependencies: ["ChargeLimitKit"],
            path: "Sources/MacStatusChargeHelper",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("SystemConfiguration")]
        ),
        .target(
            name: "ChargeLimitKit",
            path: "Sources/ChargeLimitKit"
        ),
    ]
)
