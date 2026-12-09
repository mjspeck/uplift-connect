// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "UpliftMenuBar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "UpliftMenuBar", targets: ["UpliftMenuBar"]),
        .library(name: "UpliftProtocol", targets: ["UpliftProtocol"]),
    ],
    targets: [
        .target(name: "UpliftProtocol"),
        .target(name: "UpliftTracking", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "UpliftHistory", dependencies: ["UpliftTracking"]),
        .executableTarget(name: "UpliftMenuBar", dependencies: ["UpliftProtocol", "UpliftTracking", "UpliftHistory"]),
        .testTarget(name: "UpliftProtocolTests", dependencies: ["UpliftProtocol"]),
        .testTarget(name: "UpliftTrackingTests", dependencies: ["UpliftTracking"]),
    ]
)
