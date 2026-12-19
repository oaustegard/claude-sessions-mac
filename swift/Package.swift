// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClaudeSessions",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SessionsCore", targets: ["SessionsCore"]),
        .executable(name: "cs-report", targets: ["cs-report"]),
        .executable(name: "ClaudeSessions", targets: ["ClaudeSessions"]),
    ],
    targets: [
        .target(name: "SessionsCore", path: "Sources/SessionsCore"),
        .executableTarget(name: "cs-report", dependencies: ["SessionsCore"], path: "Sources/cs-report"),
        .executableTarget(name: "ClaudeSessions", dependencies: ["SessionsCore"], path: "Sources/ClaudeSessions"),
        .testTarget(name: "SessionsCoreTests", dependencies: ["SessionsCore"], path: "Tests/SessionsCoreTests"),
    ]
)
