// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AIUsageTracker",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "AIUsageTracker", targets: ["UsageTracker"])],
    targets: [
        .target(name: "UsageCore"),
        .executableTarget(name: "UsageTracker", dependencies: ["UsageCore"]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"])
    ]
)
