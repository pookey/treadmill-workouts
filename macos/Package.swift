// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WalkingPad",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [.library(name: "PadKit", targets: ["PadKit"])],
    targets: [
        // Pure code (protocol bytes, workouts, FIT): no Bluetooth, unit-tested.
        .target(name: "PadKit", path: "Sources/PadKit"),
        .executableTarget(name: "WalkingPad", dependencies: ["PadKit"], path: "Sources/WalkingPad"),
        .testTarget(name: "PadKitTests", dependencies: ["PadKit"], path: "Tests/PadKitTests"),
    ]
)
